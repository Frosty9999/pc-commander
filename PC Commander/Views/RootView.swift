//
//  RootView.swift
//  PC Commander
//

import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if app.isConfigured {
                MainTabView()
            } else {
                ConnectView()
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { app.start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: app.enteredBackground()
            case .active: app.enteredForeground()
            default: break
            }
        }
    }
}

struct MainTabView: View {
    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "gauge.with.dots.needle.half") }
            DownloadsView()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
            ProcessesView()
                .tabItem { Label("Processes", systemImage: "list.bullet.rectangle") }
            ControlsView()
                .tabItem { Label("Controls", systemImage: "slider.horizontal.3") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(Theme.cyan)
    }
}
