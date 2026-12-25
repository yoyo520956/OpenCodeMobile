//
//  ChatView.swift
//  OpenCode Mobile — chat transcript, input bar, approval prompt
//

import SwiftUI

struct ChatView: View {
    @EnvironmentObject var store: SessionStore
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var engine: AgentEngine
    @EnvironmentObject var runtime: ISHRuntime

    @State private var input: String = ""
    @State private var showWorkdirAlert = false
    @State private var workdirDraft = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            runtimeBanner
            transcript
            if let appr = engine.pendingApproval {
                ApprovalCard(request: appr,
                             onAllow: { engine.approve() },
                             onDeny: { engine.deny() })
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            inputBar
        }
        .background(Color(red: 0.07, green: 0.08, blue: 0.09).ignoresSafeArea())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        workdirDraft = store.activeSession?.workdir ?? "/root"
                        showWorkdirAlert = true
                    } label: { Label("工作目录…", systemImage: "folder") }
                    Button(role: .destructive) {
                        if let id = store.activeSessionID { store.clearMessages(id) }
                    } label: { Label("清空对话", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("工作目录（Linux 路径）", isPresented: $showWorkdirAlert) {
            TextField("/root", text: $workdirDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let wd = workdirDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !wd.isEmpty, let id = store.activeSessionID {
                    store.setWorkdir(id, wd.hasPrefix("/") ? wd : "/" + wd)
                }
            }
        }
        .onAppear {
            Task { await runtime.prepare() }
        }
    }

    // MARK: Banner

    @ViewBuilder
    private var runtimeBanner: some View {
        switch runtime.state {
        case .ready:
            if let t = engine.currentTool, engine.isRunning {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.7)
                    Text("正在执行 \(t)…").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("第 \(engine.iterations) 轮").font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Color.white.opacity(0.04))
            }
        case .failed(let msg):
            HStack {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(msg).font(.caption)
                Spacer()
                Button("重试") { Task { await runtime.prepare() } }.font(.caption)
            }
            .padding(10)
            .background(Color.orange.opacity(0.12))
        default:
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.7)
                Text(bannerText).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(Color.white.opacity(0.04))
        }
    }

    private var bannerText: String {
        if case .preparing(let s) = runtime.state { return s }
        return "首次启动：解压 Alpine rootfs…"
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let session = store.activeSession, session.messages.isEmpty {
                        emptyState
                    }
                    if let session = store.activeSession {
                        ForEach(session.messages) { m in
                            if m.role != .tool {
                                MessageRow(message: m)
                                    .id(m.id)
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom-anchor")
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: lastMessageSignature) { _ in
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
        }
    }

    private var lastMessageSignature: String {
        guard let session = store.activeSession, let last = session.messages.last else { return "" }
        return last.id + "|" + String(last.text.count) + "|" + String(last.toolCalls.count)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "terminal.fill").foregroundStyle(.green)
                Text("OpenCode Mobile").font(.title3.bold())
            }
            Text("已内置 iSH（Alpine Linux aarch64）。直接用中文说你要干什么，我会在终端里替你干活：改代码、跑命令、装包、查文件。")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Self.suggestions, id: \.self) { s in
                    Button {
                        input = s
                        inputFocused = true
                    } label: {
                        HStack {
                            Text(s).font(.footnote).multilineTextAlignment(.leading)
                            Spacer()
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 24)
    }

    static let suggestions = [
        "看看当前目录有什么文件，介绍一下环境",
        "先 apk add python3，然后写个脚本计算 1 到 100 的和并运行",
        "查看磁盘占用最大的前 10 个目录",
    ]

    // MARK: Input bar

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("说一句话，我帮你跑完…", text: $input, axis: .vertical)
                .lineLimit(1...6)
                .focused($inputFocused)
                .padding(.vertical, 9)
                .padding(.horizontal, 12)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .onSubmit { send() }

            if engine.isRunning {
                Button {
                    engine.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.red.opacity(0.85))
                        .foregroundStyle(.white)
                        .clipShape(Circle())
                }
            } else {
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.body.weight(.bold))
                        .frame(width: 36, height: 36)
                        .background(input.trimmingCharacters(in: .whitespaces).isEmpty ? Color.gray.opacity(0.4) : Color.accentColor)
                        .foregroundStyle(.white)
                        .clipShape(Circle())
                }
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private func send() {
        let text = input
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        input = ""
        engine.send(userText: text)
    }
}

// MARK: - Message row

struct MessageRow: View {
    let message: Message

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.accentColor.opacity(0.22))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !message.text.isEmpty {
                    MarkdownText(text: message.text)
                        .textSelection(.enabled)
                        .foregroundStyle(message.isError ? Color.orange : Color.primary)
                }
                if message.isStreaming && message.text.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().scaleEffect(0.7)
                        Text("思考中…").font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(message.toolCalls) { tc in
                    ToolCallCard(record: tc)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Approval card

struct ApprovalCard: View {
    let request: ApprovalRequest
    let onAllow: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.yellow)
                Text("请求权限：\(request.toolName)").font(.headline)
                Spacer()
            }
            ScrollView {
                Text(request.detail)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
            HStack(spacing: 10) {
                Button(role: .destructive) { onDeny() } label: {
                    Text("拒绝").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { onAllow() } label: {
                    Text("允许").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(Color.yellow.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.yellow.opacity(0.4), lineWidth: 0.8))
    }
}
