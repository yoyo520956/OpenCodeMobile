//
//  SettingsView.swift
//  OpenCode Mobile — providers, model, permissions
//

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settingsStore: SettingsStore
    @State private var editing: ProviderConfig? = nil
    @State private var showSystemPrompt = false

    var body: some View {
        List {
            Section("模型 Provider") {
                ForEach(settingsStore.settings.providers) { p in
                    Button {
                        editing = p
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.body.weight(.medium))
                                Text(p.model + " · " + p.baseURL)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if p.id == settingsStore.settings.selectedProviderID {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else {
                                Image(systemName: "circle").foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        if settingsStore.settings.providers.count > 1 {
                            Button(role: .destructive) {
                                settingsStore.deleteProvider(p.id)
                            } label: { Label("删除", systemImage: "trash") }
                        }
                        Button {
                            settingsStore.settings.selectedProviderID = p.id
                        } label: { Label("设为当前", systemImage: "checkmark") }
                    }
                }
                Button {
                    settingsStore.addProvider()
                    editing = settingsStore.settings.providers.last
                } label: {
                    Label("添加 Provider", systemImage: "plus")
                }
            }

            Section("权限") {
                Picker("危险操作", selection: Binding(
                    get: { settingsStore.settings.permissionMode },
                    set: { settingsStore.settings.permissionMode = $0 }
                )) {
                    ForEach(PermissionMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                Text(permissionHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Agent") {
                Stepper("最多轮次：\(settingsStore.settings.maxIterations)",
                        value: Binding(
                            get: { settingsStore.settings.maxIterations },
                            set: { settingsStore.settings.maxIterations = $0 }
                        ), in: 1...80)
                Stepper("命令默认超时：\(Int(settingsStore.settings.commandTimeout)) 秒",
                        value: Binding(
                            get: { settingsStore.settings.commandTimeout },
                            set: { settingsStore.settings.commandTimeout = $0 }
                        ), in: 30...600, step: 30)
                Button {
                    showSystemPrompt = true
                } label: {
                    Label("附加系统提示词", systemImage: "text.alignleft")
                }
            }

            Section("关于") {
                HStack {
                    Text("内核")
                    Spacer()
                    Text("iSH-ARM64 · Alpine aarch64").foregroundStyle(.secondary)
                }
                HStack {
                    Text("版本")
                    Spacer()
                    Text("1.0.0").foregroundStyle(.secondary)
                }
            }
        }
        .sheet(item: $editing) { p in
            ProviderEditor(provider: p)
        }
        .sheet(isPresented: $showSystemPrompt) {
            NavigationStack {
                VStack {
                    TextEditor(text: Binding(
                        get: { settingsStore.settings.customSystemPrompt },
                        set: { settingsStore.settings.customSystemPrompt = $0 }
                    ))
                    .font(.system(size: 13, design: .monospaced))
                    .padding(8)
                }
                .navigationTitle("附加系统提示词")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showSystemPrompt = false }
                    }
                }
            }
        }
    }

    private var permissionHint: String {
        switch settingsStore.settings.permissionMode {
        case .ask: return "bash、写文件、编辑、抓网页前都会弹卡片询问。"
        case .autoApprove: return "全部自动执行，不再询问。"
        case .readOnly: return "只允许读类工具；bash/写文件/编辑会被拒绝。"
        }
    }
}

struct ProviderEditor: View {
    @EnvironmentObject var settingsStore: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State var provider: ProviderConfig

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("Provider 名称", text: $provider.name)
                    Picker("类型", selection: $provider.kind) {
                        ForEach(ProviderKind.allCases) { k in
                            Text(k.label).tag(k)
                        }
                    }
                    .onChange(of: provider.kind) { newKind in
                        if newKind == .anthropic && provider.baseURL.contains("openai") {
                            provider.baseURL = "https://api.anthropic.com"
                        }
                    }
                }
                Section("API") {
                    TextField("Base URL", text: $provider.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("模型", text: $provider.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API Key", text: $provider.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button("设为当前 Provider") {
                        settingsStore.settings.selectedProviderID = provider.id
                    }
                }
                Section("预设快捷填充") {
                    ForEach(ProviderConfig.presets) { p in
                        Button(p.name) {
                            provider.kind = p.kind
                            provider.baseURL = p.baseURL
                            provider.model = p.model
                        }
                    }
                }
            }
            .navigationTitle("编辑 Provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        settingsStore.updateProvider(provider)
                        dismiss()
                    }
                    .bold()
                }
            }
        }
    }
}