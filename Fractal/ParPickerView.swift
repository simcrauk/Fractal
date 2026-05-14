//
//  ParPickerView.swift
//  Sheet shown when an opened `.par` file contains more than one entry: pick
//  one to load into FractalState.
//

import SwiftUI
import AppKit

struct ParPickerView: View {
    @Environment(FractalState.self) private var state
    let parImport: ParImport

    @State private var selection: ParEntry.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(parImport.entries.count) parameter sets in “\(parImport.url.lastPathComponent)”")
                .font(.headline)

            List(parImport.entries, selection: $selection) { entry in
                HStack {
                    Text(entry.name)
                    Spacer()
                    Text(entry.fractintType).font(.caption).foregroundStyle(.secondary)
                }
                .tag(entry.id)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { load(entry) }
            }
            .frame(minHeight: 240)

            HStack {
                Spacer()
                Button("Cancel") { state.pendingParImport = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Load") {
                    if let id = selection, let entry = parImport.entries.first(where: { $0.id == id }) { load(entry) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding()
        .frame(minWidth: 380, minHeight: 340)
    }

    private func load(_ entry: ParEntry) {
        let note = ParFile.apply(entry, to: state)
        state.pendingParImport = nil
        state.snapshotNav()
        if let note {
            let a = NSAlert(); a.messageText = "Loaded with notes"; a.informativeText = note; a.runModal()
        }
    }
}
