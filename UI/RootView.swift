//
//  RootView.swift
//  OpenCode Mobile
//

import SwiftUI

struct RootView: View {
    var body: some View {
        TabView {
            ChatTab()
                .tabItem { Label("对话", systemImage: "bubble.left.and.bubble.right.fill") }
            TerminalTab()
                .tabItem { Label("终端", systemImage: "terminal.fill") }
            FilesTab()
                .tabItem { Label("文件", systemImage: "folder.fill") }
            SettingsTab()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
    }
}

// MARK: - Chat tab

struct ChatTab: View {
    @EnvironmentObject var store: SessionStore
    @State private var showSessions = false

    var body: some View {
        NavigationStack {
            ChatView()
                .navigationTitle(store.activeSession?.title ?? "OpenCode")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showSessions = true } label: {
                            Image(systemName: "list.bullet")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            store.newSession()
                        } label: {
                            Image(systemName: "square.and.pencil")
                        }
                    }
                }
                .sheet(isPresented: $showSessions) {
                    SessionListView()
                }
        }
    }
}

struct SessionListView: View {
    @EnvironmentObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: ChatSession?

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.sessions) { s in
                    Button {
                        store.activeSessionID = s.id
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.title).font(.body.weight(.medium)).lineLimit(1)
                                Text(s.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if s.id == store.activeSessionID {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            renaming = s
                        } label: { Label("重命名", systemImage: "pencil") }
                        Button(role: .destructive) {
                            store.delete(s.id)
                        } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }
            .navigationTitle("会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.newSession()
                        dismiss()
                    } label: { Image(systemName: "plus") }
                }
            }
            .alert("重命名会话", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("标题", text: Binding(
                    get: { renaming?.title ?? "" },
                    set: { renaming?.title = $0 }
                ))
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    if let r = renaming { store.rename(r.id, to: r.title) }
                    renaming = nil
                }
            }
        }
    }
}

// MARK: - Terminal tab

struct TerminalTab: View {
    var body: some View {
        NavigationStack {
            TerminalView()
                .navigationTitle("终端")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Files tab

struct FilesTab: View {
    var body: some View {
        NavigationStack {
            FileBrowserView(path: "/root")
                .navigationTitle("文件")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Settings tab

struct SettingsTab: View {
    var body: some View {
        NavigationStack {
            SettingsView()
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
