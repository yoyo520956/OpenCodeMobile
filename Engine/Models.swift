//
//  Models.swift
//  OpenCode Mobile — chat session / message / tool-call data models
//

import Foundation

enum MessageRole: String, Codable {
    case user
    case assistant
    case tool
}

enum ToolStatus: String, Codable {
    case pending
    case running
    case completed
    case failed
    case denied
}

struct ToolCallRecord: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var arguments: String          // raw JSON passed by the model
    var status: ToolStatus = .pending
    var output: String = ""
    var exitCode: Int? = nil

    var argumentsPreview: String {
        let trimmed = arguments.replacingOccurrences(of: "\n", with: " ")
        return trimmed.count > 160 ? String(trimmed.prefix(160)) + "…" : trimmed
    }

    /// Convenience accessors for the UI (decode the raw JSON into a dict).
    var argDict: [String: Any] {
        guard let data = arguments.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    var summary: String {
        let a = argDict
        switch name {
        case "bash":
            return (a["command"] as? String) ?? argumentsPreview
        case "read_file", "write_file", "edit_file", "list_dir":
            return (a["path"] as? String) ?? argumentsPreview
        case "grep", "glob":
            return (a["pattern"] as? String) ?? argumentsPreview
        default:
            return argumentsPreview
        }
    }
}

struct Message: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var role: MessageRole
    var text: String = ""
    var toolCalls: [ToolCallRecord] = []
    var toolCallID: String? = nil        // for role == .tool
    var toolName: String? = nil
    var createdAt: Date = Date()
    var isStreaming: Bool = false
    var isError: Bool = false
}

struct ChatSession: Identifiable, Codable {
    var id: String = UUID().uuidString
    var title: String = "新会话"
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var messages: [Message] = []
    var workdir: String = "/root"

    /// The first user line, trimmed, used as the session title.
    var derivedTitle: String {
        if let m = messages.first(where: { $0.role == .user && !$0.text.isEmpty }) {
            let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.count > 28 ? String(t.prefix(28)) + "…" : t
        }
        return "新会话"
    }
}

struct ApprovalRequest: Identifiable {
    let id = UUID().uuidString
    let toolName: String
    let summary: String
    let detail: String
}
