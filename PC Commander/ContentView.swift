//
//  ContentView.swift
//  PC Commander
//

import SwiftUI

struct ContentView: View {
    @State private var app = AppState()

    var body: some View {
        RootView()
            .environment(app)
    }
}

#Preview {
    ContentView()
}
