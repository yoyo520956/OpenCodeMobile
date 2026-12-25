//
//  Store.swift
//  OpenCode Mobile — settings + session persistence
//

import Foundation
import Combine

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet { settings.save() }
    }

    init() {
        var s = AppSettings.load()
        if s.providers.isEmpty {
            s.providers = ProviderConfig.presets
            s.selectedProviderID = s.providers.first?.id
        }
        self.settings = s
    }

    var selectedProvider: ProviderConfig? { settings.selectedProvider }

    func updateProvider(_ p: ProviderConfig) {
        if let i = settings.providers.firstIndex(where: { $0.id == p.id }) {
            settings.providers[i] = p
        } else {
            settings.providers.append(p)
        }
    }

    func addProvider() {
        var p = ProviderConfig.presets[0]
        p.id = UUID().uuidString
        p.name = "自定义 Provider"
        p.apiKey = ""
        settings.providers.append(p)
        settings.selectedProviderID = p.id
    }

    func deleteProvider(_ id: String) {
        settings.providers.removeAll { $0.id == id }
        if settings.selectedProviderID == id {
            settings.selectedProviderID = settings.providers.first?.id
        }
    }
}

@MainActor
final class SessionStore: ObservableObject {
    @Published var sessions: [ChatSession] = []
    @Published var activeSessionID: String? = nil

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("ocm-sessions.json")
    }

    init() {
        load()
        if sessions.isEmpty {
            let s = ChatSession()
            sessions = [s]
            activeSessionID = s.id
        } else {
            activeSessionID = sessions.first?.id
        }
    }

    var activeSession: ChatSession? {
        guard let id = activeSessionID else { return nil }
        return sessions.first(where: { $0.id == id })
    }

    var activeIndex: Int? {
        guard let id = activeSessionID else { return nil }
        return sessions.firstIndex(where: { $0.id == id })
    }

    func newSession(workdir: String = "/root") {
        var s = ChatSession()
        s.workdir = workdir
        sessions.insert(s, at: 0)
        activeSessionID = s.id
        save()
    }

    func delete(_ id: String) {
        sessions.removeAll { $0.id == id }
        if activeSessionID == id {
            activeSessionID = sessions.first?.id
        }
        if sessions.isEmpty {
            newSession()
        }
        save()
    }

    func rename(_ id: String, to title: String) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].title = title
        save()
    }

    func setWorkdir(_ id: String, _ workdir: String) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].workdir = workdir
        save()
    }

    func clearMessages(_ id: String) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].messages = []
        sessions[i].title = "新会话"
        save()
    }

    func appendMessage(_ msg: Message, to sessionID: String) {
        guard let i = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[i].messages.append(msg)
        sessions[i].updatedAt = Date()
        if sessions[i].title == "新会话" && msg.role == .user {
            sessions[i].title = sessions[i].derivedTitle
        }
        save()
    }

    func updateMessage(_ msg: Message, in sessionID: String) {
        guard let i = sessions.firstIndex(where: { $0.id == sessionID }),
              let j = sessions[i].messages.firstIndex(where: { $0.id == msg.id }) else { return }
        sessions[i].messages[j] = msg
        sessions[i].updatedAt = Date()
    }

    func mutateMessage(sessionID: String, messageID: String, _ body: (inout Message) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.id == sessionID }),
              let j = sessions[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
        body(&sessions[i].messages[j])
        sessions[i].updatedAt = Date()
    }

    func save() {
        do {
            let data = try JSONEncoder().encode(sessions)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[OCM] session save failed: \(error)")
        }
    }

    func load() {
        do {
            let data = try Data(contentsOf: fileURL)
            sessions = try JSONDecoder().decode([ChatSession].self, from: data)
            sessions.sort { $0.updatedAt > $1.updatedAt }
        } catch {
            sessions = []
        }
    }
}
