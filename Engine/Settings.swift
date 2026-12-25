//
//  Settings.swift
//  OpenCode Mobile
//

import Foundation

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case openAICompatible
    case anthropic

    var id: String { rawValue }
    var label: String {
        switch self {
        case .openAICompatible: return "OpenAI 兼容"
        case .anthropic: return "Anthropic"
        }
    }
}

enum PermissionMode: String, Codable, CaseIterable, Identifiable {
    case ask          // 每次写操作/命令都询问
    case autoApprove  // 全部自动批准
    case readOnly     // 只允许读，任何写操作直接拒绝

    var id: String { rawValue }
    var label: String {
        switch self {
        case .ask: return "危险操作需确认"
        case .autoApprove: return "全部自动批准"
        case .readOnly: return "只读模式"
        }
    }
}

struct ProviderConfig: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var kind: ProviderKind
    var baseURL: String
    var apiKey: String
    var model: String
    var extraHeaders: [String: String] = [:]

    static let presets: [ProviderConfig] = [
        ProviderConfig(name: "OpenAI 兼容", kind: .openAICompatible,
                       baseURL: "https://api.openai.com/v1", apiKey: "", model: "gpt-4.1"),
        ProviderConfig(name: "DeepSeek", kind: .openAICompatible,
                       baseURL: "https://api.deepseek.com/v1", apiKey: "", model: "deepseek-chat"),
        ProviderConfig(name: "Kimi / Moonshot", kind: .openAICompatible,
                       baseURL: "https://api.moonshot.cn/v1", apiKey: "", model: "kimi-k2-0711-preview"),
        ProviderConfig(name: "智谱 GLM", kind: .openAICompatible,
                       baseURL: "https://open.bigmodel.cn/api/paas/v4", apiKey: "", model: "glm-4.6"),
        ProviderConfig(name: "Anthropic", kind: .anthropic,
                       baseURL: "https://api.anthropic.com", apiKey: "", model: "claude-sonnet-4-5"),
    ]
}

struct AppSettings: Codable {
    var providers: [ProviderConfig] = []
    var selectedProviderID: String? = nil
    var permissionMode: PermissionMode = .ask
    var maxIterations: Int = 30
    var commandTimeout: Double = 120
    var customSystemPrompt: String = ""

    static func load() -> AppSettings {
        if let data = UserDefaults.standard.data(forKey: "ocm.settings.v1"),
           let s = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return s
        }
        var s = AppSettings()
        s.providers = ProviderConfig.presets
        s.selectedProviderID = s.providers.first?.id
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "ocm.settings.v1")
        }
    }

    var selectedProvider: ProviderConfig? {
        if let id = selectedProviderID, let p = providers.first(where: { $0.id == id }) { return p }
        return providers.first
    }
}
