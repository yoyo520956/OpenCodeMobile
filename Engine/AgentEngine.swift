//
//  AgentEngine.swift
//  OpenCode Mobile — the agent loop (LLM ↔ tools ↔ iSH)
//

import Foundation
import SwiftUI

@MainActor
final class AgentEngine: ObservableObject {

    @Published var isRunning: Bool = false
    @Published var pendingApproval: ApprovalRequest? = nil
    @Published var currentTool: String? = nil
    @Published var iterations: Int = 0

    private var approvalCont: CheckedContinuation<Bool, Never>?
    private var runTask: Task<Void, Never>?

    let runtime = ISHRuntime.shared
    let store: SessionStore
    let settingsStore: SettingsStore

    init(store: SessionStore, settingsStore: SettingsStore) {
        self.store = store
        self.settingsStore = settingsStore
    }

    // MARK: - Public API

    func send(userText: String) {
        let text = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        guard let sid = store.activeSessionID else { return }

        guard let provider = settingsStore.selectedProvider else {
            appendSystemError("未配置模型 Provider，请到设置里填 API Key。", sid)
            return
        }

        store.appendMessage(Message(role: .user, text: text), to: sid)
        store.save()

        runTask = Task { [weak self] in
            guard let self else { return }
            await self.runLoop(sessionID: sid, provider: provider)
        }
    }

    func stop() {
        runTask?.cancel()
        if let c = approvalCont {
            approvalCont = nil
            pendingApproval = nil
            c.resume(returning: false)
        }
    }

    func approve() {
        pendingApproval = nil
        approvalCont?.resume(returning: true)
        approvalCont = nil
    }

    func deny() {
        pendingApproval = nil
        approvalCont?.resume(returning: false)
        approvalCont = nil
    }

    // MARK: - Loop

    private func runLoop(sessionID sid: String, provider: ProviderConfig) async {
        isRunning = true
        defer {
            isRunning = false
            currentTool = nil
            iterations = 0
            store.save()
        }

        await runtime.prepare()
        if runtime.state != .ready {
            appendSystemError("iSH 运行时没有就绪：\(runtime.state)", sid)
            return
        }

        let maxIter = max(1, settingsStore.settings.maxIterations)
        for iteration in 0..<maxIter {
            if Task.isCancelled { break }
            iterations = iteration + 1

            guard let idx = store.sessions.firstIndex(where: { $0.id == sid }) else { break }
            let session = store.sessions[idx]
            let history = session.messages
            let system = Prompts.systemPrompt(cwd: session.workdir)

            let assistantID = UUID().uuidString
            var placeholder = Message(role: .assistant)
            placeholder.id = assistantID
            placeholder.isStreaming = true
            store.appendMessage(placeholder, to: sid)

            let result: LLMResult
            do {
                result = try await LLMClient.stream(
                    provider: provider,
                    messages: history,
                    system: system,
                    tools: ToolCatalog.definitions,
                    onDelta: { [weak self] delta in
                        self?.store.mutateMessage(sessionID: sid, messageID: assistantID) { $0.text += delta }
                    },
                    onReasoning: { _ in }
                )
            } catch {
                let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.store.mutateMessage(sessionID: sid, messageID: assistantID) { m in
                    m.isStreaming = false
                    m.isError = true
                    m.text = (m.text.isEmpty ? "" : m.text + "\n\n") + "⚠️ " + msg
                }
                break
            }

            if Task.isCancelled {
                store.mutateMessage(sessionID: sid, messageID: assistantID) { $0.isStreaming = false }
                break
            }

            // Record tool calls
            store.mutateMessage(sessionID: sid, messageID: assistantID) { m in
                m.isStreaming = false
                m.toolCalls = result.toolCalls.map {
                    ToolCallRecord(id: $0.id, name: $0.name, arguments: $0.arguments)
                }
            }

            if result.toolCalls.isEmpty { break }

            // Execute each tool call
            for tc in result.toolCalls {
                if Task.isCancelled { break }
                currentTool = tc.name
                let argsDict = Self.parseArgs(tc.arguments)

                let approved = await checkPermission(name: tc.name, args: argsDict, sessionID: sid)
                if !approved {
                    setToolState(sessionID: sid, assistantID: assistantID, toolID: tc.id,
                                 status: .denied, output: "用户拒绝了该操作", exitCode: nil)
                    store.appendMessage(Message(role: .tool,
                                                text: "用户拒绝了该工具调用。请换一种方式，或直接询问用户。",
                                                toolCallID: tc.id, toolName: tc.name), to: sid)
                    continue
                }

                setToolState(sessionID: sid, assistantID: assistantID, toolID: tc.id,
                             status: .running, output: "", exitCode: nil)

                let cwd = store.sessions.first(where: { $0.id == sid })?.workdir ?? "/root"
                let (output, exitCode) = await ToolExecutor.execute(name: tc.name, args: argsDict,
                                                                    cwd: cwd, runtime: runtime)
                let ok = (exitCode == nil) || (exitCode == 0)
                let clipped = output.count > 30000 ? String(output.prefix(30000)) + "\n…[输出已截断]" : output
                setToolState(sessionID: sid, assistantID: assistantID, toolID: tc.id,
                             status: ok ? .completed : .failed, output: clipped, exitCode: exitCode)
                store.appendMessage(Message(role: .tool,
                                            text: clipped.isEmpty ? "(无输出)" : clipped,
                                            toolCallID: tc.id, toolName: tc.name), to: sid)
                store.save()
            }
        }
        currentTool = nil
        store.save()
    }

    // MARK: - Helpers

    private func appendSystemError(_ text: String, _ sid: String) {
        var m = Message(role: .assistant, text: "⚠️ " + text)
        m.isError = true
        store.appendMessage(m, to: sid)
    }

    static func parseArgs(_ raw: String) -> [String: Any] {
        guard let d = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    private func setToolState(sessionID: String, assistantID: String, toolID: String,
                              status: ToolStatus, output: String, exitCode: Int?) {
        store.mutateMessage(sessionID: sessionID, messageID: assistantID) { m in
            if let i = m.toolCalls.firstIndex(where: { $0.id == toolID }) {
                m.toolCalls[i].status = status
                if !output.isEmpty { m.toolCalls[i].output = output }
                m.toolCalls[i].exitCode = exitCode
            }
        }
    }

    private func checkPermission(name: String, args: [String: Any], sessionID: String) async -> Bool {
        let mode = settingsStore.settings.permissionMode
        let needs = ToolCatalog.requiresApproval(name)
        if !needs { return true }
        switch mode {
        case .autoApprove:
            return true
        case .readOnly:
            return false
        case .ask:
            let req = makeApproval(name: name, args: args)
            pendingApproval = req
            let allowed = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                self.approvalCont = c
            }
            return allowed
        }
    }

    private func makeApproval(name: String, args: [String: Any]) -> ApprovalRequest {
        var detail = ""
        let summary: String
        switch name {
        case "bash":
            let cmd = (args["command"] as? String) ?? ""
            summary = cmd
            detail = cmd
        case "write_file":
            let path = (args["path"] as? String) ?? ""
            let content = (args["content"] as? String) ?? ""
            summary = path
            detail = "写入 \(content.utf8.count) 字节\n\n" + String(content.prefix(3000))
        case "edit_file":
            let path = (args["path"] as? String) ?? ""
            summary = path
            let old = (args["old_string"] as? String) ?? ""
            let new = (args["new_string"] as? String) ?? ""
            detail = "替换：\n- " + old + "\n+ " + new
        case "webfetch":
            summary = (args["url"] as? String) ?? ""
            detail = summary
        default:
            summary = name
            detail = "\(args)"
        }
        return ApprovalRequest(toolName: name, summary: summary, detail: detail)
    }
}
