//
//  FractalApp.swift
//

import SwiftUI

@main
struct FractalApp: App {
    @State private var state = FractalState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(state)
        }
        .windowResizability(.contentMinSize)
        .commands { FractalCommands(state: state) }
    }
}
