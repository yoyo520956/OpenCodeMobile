//
//  LLM.swift
//  OpenCode Mobile — streaming LLM client (OpenAI-compatible + Anthropic)
//

import Foundation

struct LLMToolDef {
    let name: String
    let description: String
    let parameters: [String: Any]
}

struct LLMToolCall {
    let id: String
    let name: String
    let arguments: String
}

struct LLMResult {
    var text: String = ""
    var reasoning: String = ""
    var toolCalls: [LLMToolCall] = []
    var stopReason: String? = nil
}

enum LLMError: LocalizedError {
    case missingKey
    case http(Int, String)
    case badResponse(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingKey: return "未配置 API Key"
        case .http(let code, let body): return "HTTP \(code): \(body.prefix(600))"
        case .badResponse(let s): return "响应异常: \(s)"
        case .cancelled: return "已取消"
        }
    }
}

enum LLMClient {

    static func stream(provider: ProviderConfig,
                       messages: [Message],
                       system: String,
                       tools: [LLMToolDef],
                       onDelta: @escaping @MainActor (String) -> Void,
                       onReasoning: @escaping @MainActor (String) -> Void) async throws -> LLMResult {
        guard !provider.apiKey.isEmpty else { throw LLMError.missingKey }
        switch provider.kind {
        case .openAICompatible:
            return try await streamOpenAI(provider: provider, messages: messages, system: system,
                                          tools: tools, onDelta: onDelta, onReasoning: onReasoning)
        case .anthropic:
            return try await streamAnthropic(provider: provider, messages: messages, system: system,
                                             tools: tools, onDelta: onDelta, onReasoning: onReasoning)
        }
    }

    // MARK: - OpenAI compatible

    static func openAIBody(provider: ProviderConfig, messages: [Message], system: String, tools: [LLMToolDef], stream: Bool) -> [String: Any] {
        var arr: [[String: Any]] = []
        if !system.isEmpty {
            arr.append(["role": "system", "content": system])
        }
        for m in messages {
            switch m.role {
            case .user:
                arr.append(["role": "user", "content": m.text])
            case .assistant:
                var d: [String: Any] = ["role": "assistant"]
                d["content"] = m.text.isEmpty ? NSNull() : m.text
                if !m.toolCalls.isEmpty {
                    d["tool_calls"] = m.toolCalls.map { tc -> [String: Any] in
                        ["id": tc.id, "type": "function",
                         "function": ["name": tc.name, "arguments": tc.arguments.isEmpty ? "{}" : tc.arguments]]
                    }
                }
                arr.append(d)
            case .tool:
                arr.append(["role": "tool",
                            "tool_call_id": m.toolCallID ?? "",
                            "content": m.text])
            }
        }
        var body: [String: Any] = [
            "model": provider.model,
            "messages": arr,
            "stream": stream
        ]
        if !tools.isEmpty {
            body["tools"] = tools.map { t -> [String: Any] in
                ["type": "function",
                 "function": ["name": t.name, "description": t.description, "parameters": t.parameters]]
            }
        }
        return body
    }

    static func streamOpenAI(provider: ProviderConfig, messages: [Message], system: String,
                             tools: [LLMToolDef],
                             onDelta: @escaping @MainActor (String) -> Void,
                             onReasoning: @escaping @MainActor (String) -> Void) async throws -> LLMResult {
        var base = provider.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !base.hasSuffix("/chat/completions") { base += "/chat/completions" }
        guard let url = URL(string: base) else { throw LLMError.badResponse("bad baseURL") }

        let body = openAIBody(provider: provider, messages: messages, system: system, tools: tools, stream: true)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(provider.apiKey)", forHTTPHeaderField: "Authorization")
        for (k, v) in provider.extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        guard let http = response as? HTTPURLResponse else { throw LLMError.badResponse("no HTTP response") }
        if http.statusCode >= 400 {
            var errText = ""
            for try await line in bytes.lines { errText += line }
            throw LLMError.http(http.statusCode, errText)
        }

        var result = LLMResult()
        var toolAcc: [Int: (id: String, name: String, args: String)] = [:]

        for try await line in bytes.lines {
            if Task.isCancelled { throw LLMError.cancelled }
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            if let errObj = json["error"] as? [String: Any] {
                throw LLMError.badResponse((errObj["message"] as? String) ?? "\(errObj)")
            }
            guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else { continue }
            guard let delta = first["delta"] as? [String: Any] else { continue }

            if let r = delta["reasoning_content"] as? String, !r.isEmpty {
                result.reasoning += r
                await onReasoning(r)
            }
            if let c = delta["content"] as? String, !c.isEmpty {
                result.text += c
                await onDelta(c)
            }
            if let tcs = delta["tool_calls"] as? [[String: Any]] {
                for tc in tcs {
                    let idx = (tc["index"] as? Int) ?? 0
                    var cur = toolAcc[idx] ?? (id: "", name: "", args: "")
                    if let id = tc["id"] as? String, !id.isEmpty { cur.id = id }
                    if let fn = tc["function"] as? [String: Any] {
                        if let n = fn["name"] as? String, !n.isEmpty { cur.name += n }
                        if let a = fn["arguments"] as? String { cur.args += a }
                    }
                    toolAcc[idx] = cur
                }
            }
            if let fr = first["finish_reason"] as? String { result.stopReason = fr }
        }

        for idx in toolAcc.keys.sorted() {
            if let t = toolAcc[idx], !t.name.isEmpty {
                result.toolCalls.append(LLMToolCall(id: t.id.isEmpty ? UUID().uuidString : t.id,
                                                    name: t.name, arguments: t.args.isEmpty ? "{}" : t.args))
            }
        }
        return result
    }

    // MARK: - Anthropic

    static func anthropicBody(provider: ProviderConfig, messages: [Message], system: String, tools: [LLMToolDef]) -> [String: Any] {
        var out: [[String: Any]] = []
        func appendBlocks(role: String, blocks: [[String: Any]]) {
            if blocks.isEmpty { return }
            if let last = out.last, (last["role"] as? String) == role,
               var lastBlocks = last["content"] as? [[String: Any]] {
                lastBlocks.append(contentsOf: blocks)
                out[out.count - 1] = ["role": role, "content": lastBlocks]
            } else {
                out.append(["role": role, "content": blocks])
            }
        }
        for m in messages {
            switch m.role {
            case .user:
                appendBlocks(role: "user", blocks: [["type": "text", "text": m.text.isEmpty ? " " : m.text]])
            case .assistant:
                var blocks: [[String: Any]] = []
                if !m.text.isEmpty { blocks.append(["type": "text", "text": m.text]) }
                for tc in m.toolCalls {
                    var inputObj: Any = [String: Any]()
                    if let d = tc.arguments.data(using: .utf8),
                       let o = try? JSONSerialization.jsonObject(with: d) { inputObj = o }
                    blocks.append(["type": "tool_use", "id": tc.id, "name": tc.name, "input": inputObj])
                }
                if blocks.isEmpty { blocks.append(["type": "text", "text": "(no output)"]) }
                appendBlocks(role: "assistant", blocks: blocks)
            case .tool:
                appendBlocks(role: "user", blocks: [[
                    "type": "tool_result",
                    "tool_use_id": m.toolCallID ?? "",
                    "content": m.text.isEmpty ? "(empty)" : m.text
                ]])
            }
        }
        var body: [String: Any] = [
            "model": provider.model,
            "max_tokens": 8192,
            "messages": out,
            "stream": true
        ]
        if !system.isEmpty { body["system"] = system }
        if !tools.isEmpty {
            body["tools"] = tools.map { t -> [String: Any] in
                ["name": t.name, "description": t.description, "input_schema": t.parameters]
            }
        }
        return body
    }

    static func streamAnthropic(provider: ProviderConfig, messages: [Message], system: String,
                                tools: [LLMToolDef],
                                onDelta: @escaping @MainActor (String) -> Void,
                                onReasoning: @escaping @MainActor (String) -> Void) async throws -> LLMResult {
        var base = provider.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !base.hasSuffix("/v1/messages") { base += "/v1/messages" }
        guard let url = URL(string: base) else { throw LLMError.badResponse("bad baseURL") }

        let body = anthropicBody(provider: provider, messages: messages, system: system, tools: tools)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(provider.apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in provider.extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        guard let http = response as? HTTPURLResponse else { throw LLMError.badResponse("no HTTP response") }
        if http.statusCode >= 400 {
            var errText = ""
            for try await line in bytes.lines { errText += line }
            throw LLMError.http(http.statusCode, errText)
        }

        var result = LLMResult()
        var toolAcc: [Int: (id: String, name: String, args: String)] = [:]

        for try await line in bytes.lines {
            if Task.isCancelled { throw LLMError.cancelled }
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = json["type"] as? String else { continue }

            switch type {
            case "content_block_start":
                let index = (json["index"] as? Int) ?? 0
                if let block = json["content_block"] as? [String: Any],
                   (block["type"] as? String) == "tool_use" {
                    toolAcc[index] = (id: (block["id"] as? String) ?? "", name: (block["name"] as? String) ?? "", args: "")
                }
            case "content_block_delta":
                let index = (json["index"] as? Int) ?? 0
                if let delta = json["delta"] as? [String: Any] {
                    let dtype = (delta["type"] as? String) ?? ""
                    if dtype == "text_delta", let t = delta["text"] as? String, !t.isEmpty {
                        result.text += t
                        await onDelta(t)
                    } else if dtype == "thinking_delta", let t = delta["thinking"] as? String, !t.isEmpty {
                        result.reasoning += t
                        await onReasoning(t)
                    } else if dtype == "input_json_delta", let p = delta["partial_json"] as? String {
                        var cur = toolAcc[index] ?? (id: UUID().uuidString, name: "", args: "")
                        cur.args += p
                        toolAcc[index] = cur
                    }
                }
            case "message_delta":
                if let delta = json["delta"] as? [String: Any], let sr = delta["stop_reason"] as? String {
                    result.stopReason = sr
                }
            case "error":
                let msg = ((json["error"] as? [String: Any])?["message"] as? String) ?? "\(json)"
                throw LLMError.badResponse(msg)
            default:
                break
            }
        }

        for idx in toolAcc.keys.sorted() {
            if let t = toolAcc[idx], !t.name.isEmpty {
                result.toolCalls.append(LLMToolCall(id: t.id.isEmpty ? UUID().uuidString : t.id,
                                                    name: t.name, arguments: t.args.isEmpty ? "{}" : t.args))
            }
        }
        return result
    }
}
