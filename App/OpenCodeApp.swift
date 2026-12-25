//
//  OpenCodeApp.swift
//  OpenCode Mobile
//

import SwiftUI

@main
@MainActor
struct OpenCodeApp: App {
    @StateObject private var store: SessionStore
    @StateObject private var settingsStore: SettingsStore
    @StateObject private var engine: AgentEngine

    init() {
        let s = SessionStore()
        let st = SettingsStore()
        let e = AgentEngine(store: s, settingsStore: st)
        _store = StateObject(wrappedValue: s)
        _settingsStore = StateObject(wrappedValue: st)
        _engine = StateObject(wrappedValue: e)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(settingsStore)
                .environmentObject(engine)
                .environmentObject(ISHRuntime.shared)
                .preferredColorScheme(.dark)
        }
    }
}
