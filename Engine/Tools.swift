//
//  Tools.swift
//  OpenCode Mobile — tool catalog and executor (routed through the iSH guest)
//

import Foundation

enum ToolCatalog {

    static let writeTools: Set<String> = ["bash", "write_file", "edit_file", "webfetch"]

    static var definitions: [LLMToolDef] {
        return [
            LLMToolDef(
                name: "bash",
                description: "在用户的 iOS 设备上执行 shell 命令（Alpine Linux aarch64，iSH 内核）。用于运行程序、安装包（apk add）、git、构建、测试、文件操作等。每次调用是新 shell，工作目录保持不变。返回退出码与输出。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "command": ["type": "string", "description": "要执行的 shell 命令"],
                        "timeout": ["type": "integer", "description": "超时秒数（可选，默认 120）"],
                        "workdir": ["type": "string", "description": "可选：命令的工作目录（绝对路径）"]
                    ],
                    "required": ["command"]
                ]
            ),
            LLMToolDef(
                name: "read_file",
                description: "读取文件内容（带行号）。可用 offset/limit 读取片段。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "文件路径（绝对路径或相对当前工作目录）"],
                        "offset": ["type": "integer", "description": "起始行（1 开始，可选）"],
                        "limit": ["type": "integer", "description": "最多读取行数（可选）"]
                    ],
                    "required": ["path"]
                ]
            ),
            LLMToolDef(
                name: "write_file",
                description: "创建或覆盖文件。会按需创建父目录。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "文件路径"],
                        "content": ["type": "string", "description": "完整文件内容"]
                    ],
                    "required": ["path", "content"]
                ]
            ),
            LLMToolDef(
                name: "edit_file",
                description: "把文件里的 old_string 精确替换成 new_string。默认 old_string 必须唯一出现；replace_all=true 时替换所有出现。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "文件路径"],
                        "old_string": ["type": "string", "description": "要被替换的原文（必须与文件内容逐字一致）"],
                        "new_string": ["type": "string", "description": "替换后的文本"],
                        "replace_all": ["type": "boolean", "description": "是否替换所有匹配（默认 false）"]
                    ],
                    "required": ["path", "old_string", "new_string"]
                ]
            ),
            LLMToolDef(
                name: "list_dir",
                description: "列出目录内容（含隐藏文件与权限）。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "目录路径，默认当前工作目录"]
                    ],
                    "required": []
                ]
            ),
            LLMToolDef(
                name: "grep",
                description: "在文件树中递归搜索文本（正则，grep -rnE）。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "pattern": ["type": "string", "description": "正则表达式"],
                        "path": ["type": "string", "description": "搜索目录或文件，默认当前工作目录"],
                        "include": ["type": "string", "description": "可选：只搜索匹配的文件名，如 *.swift"]
                    ],
                    "required": ["pattern"]
                ]
            ),
            LLMToolDef(
                name: "glob",
                description: "按文件名模式查找文件（find -name），返回匹配的路径列表。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "pattern": ["type": "string", "description": "文件名模式，如 *.py 或 config*"],
                        "path": ["type": "string", "description": "起点目录，默认当前工作目录"]
                    ],
                    "required": ["pattern"]
                ]
            ),
            LLMToolDef(
                name: "webfetch",
                description: "抓取网页并返回文本（优先 Markdown/纯文本，HTML 会去标签）。",
                parameters: [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string", "description": "要抓取的 URL"],
                        "max_chars": ["type": "integer", "description": "最多返回字符数（默认 12000）"]
                    ],
                    "required": ["url"]
                ]
            )
        ]
    }

    static func requiresApproval(_ name: String) -> Bool {
        writeTools.contains(name)
    }
}

// MARK: - Executor

enum ToolExecutor {

    static func shellQuote(_ s: String) -> String {
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func resolve(_ path: String, cwd: String) -> String {
        if path.hasPrefix("/") { return path }
        let base = cwd.isEmpty ? "/root" : cwd
        if base == "/" { return "/" + path }
        return base.hasSuffix("/") ? base + path : base + "/" + path
    }

    /// Execute a tool call. Returns (output, exitCode).
    static func execute(name: String, args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        switch name {
        case "bash":
            return await bash(args: args, cwd: cwd, runtime: runtime)
        case "read_file":
            return await readFile(args: args, cwd: cwd, runtime: runtime)
        case "write_file":
            return await writeFile(args: args, cwd: cwd, runtime: runtime)
        case "edit_file":
            return await editFile(args: args, cwd: cwd, runtime: runtime)
        case "list_dir":
            return await listDir(args: args, cwd: cwd, runtime: runtime)
        case "grep":
            return await grep(args: args, cwd: cwd, runtime: runtime)
        case "glob":
            return await glob(args: args, cwd: cwd, runtime: runtime)
        case "webfetch":
            return await webFetch(args: args, runtime: runtime)
        default:
            return ("未知工具: \(name)", 1)
        }
    }

    // MARK: individual tools

    static func bash(args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        let command = (args["command"] as? String) ?? ""
        if command.isEmpty { return ("command 为空", 1) }
        let wd = (args["workdir"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? cwd
        let timeout = Double((args["timeout"] as? Int) ?? 120)
        let r = await runtime.run(command: command, cwd: wd, timeout: max(5, min(timeout, 600)))
        var out = r.combined
        if r.timedOut { out += "\n[命令超时，已终止]" }
        if out.isEmpty { out = "(无输出，退出码 \(r.exitCode))" }
        return (out, r.exitCode)
    }

    static func readFile(args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        guard let rawPath = args["path"] as? String, !rawPath.isEmpty else { return ("缺少 path", 1) }
        let path = resolve(rawPath, cwd: cwd)
        let r = await runtime.run(command: "base64 < \(shellQuote(path)) 2>&1", cwd: cwd, timeout: 60)
        if r.exitCode != 0 { return (r.combined, r.exitCode) }
        guard let data = Data(base64Encoded: r.stdout.replacingOccurrences(of: "\n", with: "").trimmingCharacters(in: .whitespacesAndNewlines)),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return ("无法解码文件内容", 1)
        }
        let lines = text.components(separatedBy: "\n")
        let offset = max(1, (args["offset"] as? Int) ?? 1)
        let limit = max(1, min((args["limit"] as? Int) ?? 2000, 4000))
        let startIdx = min(offset - 1, max(0, lines.count - 1))
        let endIdx = min(lines.count, startIdx + limit)
        var out = ""
        for i in startIdx..<endIdx {
            out += String(format: "%6d\t", i + 1) + lines[i] + "\n"
        }
        if lines.count > endIdx { out += "…（共 \(lines.count) 行，还有更多）" }
        return (out, 0)
    }

    static func writeFile(args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        guard let rawPath = args["path"] as? String, !rawPath.isEmpty else { return ("缺少 path", 1) }
        let content = (args["content"] as? String) ?? ""
        let path = resolve(rawPath, cwd: cwd)
        let b64 = Data(content.utf8).base64EncodedString()
        let cmd = "mkdir -p \"$(dirname \(shellQuote(path)))\" && printf '%s' \(shellQuote(b64)) | base64 -d > \(shellQuote(path)) && echo OK"
        let r = await runtime.run(command: cmd, cwd: cwd, timeout: 60)
        if r.exitCode == 0 { return ("已写入 \(path)（\(content.utf8.count) 字节）", 0) }
        return (r.combined, r.exitCode)
    }

    static func editFile(args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        guard let rawPath = args["path"] as? String, !rawPath.isEmpty else { return ("缺少 path", 1) }
        guard let oldString = args["old_string"] as? String, !oldString.isEmpty else { return ("缺少 old_string", 1) }
        let newString = (args["new_string"] as? String) ?? ""
        let replaceAll = (args["replace_all"] as? Bool) ?? false
        let path = resolve(rawPath, cwd: cwd)

        let r = await runtime.run(command: "base64 < \(shellQuote(path)) 2>&1", cwd: cwd, timeout: 60)
        if r.exitCode != 0 { return (r.combined, r.exitCode) }
        guard let data = Data(base64Encoded: r.stdout.replacingOccurrences(of: "\n", with: "").trimmingCharacters(in: .whitespacesAndNewlines)),
              let text = String(data: data, encoding: .utf8) else {
            return ("无法读取或解码文件", 1)
        }
        let occurrences = text.components(separatedBy: oldString).count - 1
        if occurrences == 0 { return ("没有找到 old_string，版本可能有变化。请先 read_file 确认原文", 1) }
        if occurrences > 1 && !replaceAll {
            return ("old_string 出现了 \(occurrences) 次，请提供更长更唯一的片段，或设置 replace_all=true", 1)
        }
        let updated = text.replacingOccurrences(of: oldString, with: newString)
        let b64 = Data(updated.utf8).base64EncodedString()
        let cmd = "printf '%s' \(shellQuote(b64)) | base64 -d > \(shellQuote(path)) && echo OK"
        let w = await runtime.run(command: cmd, cwd: cwd, timeout: 60)
        if w.exitCode == 0 {
            return ("已编辑 \(path)：替换 \(replaceAll ? occurrences : 1) 处", 0)
        }
        return (w.combined, w.exitCode)
    }

    static func listDir(args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        let raw = (args["path"] as? String) ?? ""
        let path = raw.isEmpty ? cwd : resolve(raw, cwd: cwd)
        let r = await runtime.run(command: "ls -la \(shellQuote(path)) 2>&1 | head -300", cwd: cwd, timeout: 30)
        return (r.combined, r.exitCode)
    }

    static func grep(args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        guard let pattern = args["pattern"] as? String, !pattern.isEmpty else { return ("缺少 pattern", 1) }
        let raw = (args["path"] as? String) ?? ""
        let path = raw.isEmpty ? cwd : resolve(raw, cwd: cwd)
        var cmd = "grep -rnE -- \(shellQuote(pattern)) \(shellQuote(path)) 2>/dev/null | head -200"
        if let include = args["include"] as? String, !include.isEmpty {
            cmd = "grep -rnE --include=\(shellQuote(include)) -- \(shellQuote(pattern)) \(shellQuote(path)) 2>/dev/null | head -200"
        }
        let r = await runtime.run(command: cmd, cwd: cwd, timeout: 60)
        if r.combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ("没有匹配", 0) }
        return (r.combined, 0)
    }

    static func glob(args: [String: Any], cwd: String, runtime: ISHRuntime) async -> (String, Int?) {
        guard let pattern = args["pattern"] as? String, !pattern.isEmpty else { return ("缺少 pattern", 1) }
        let raw = (args["path"] as? String) ?? ""
        let path = raw.isEmpty ? cwd : resolve(raw, cwd: cwd)
        let cmd = "find \(shellQuote(path)) -name \(shellQuote(pattern)) 2>/dev/null | head -200"
        let r = await runtime.run(command: cmd, cwd: cwd, timeout: 60)
        if r.combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return ("没有匹配", 0) }
        return (r.combined, 0)
    }

    static func webFetch(args: [String: Any], runtime: ISHRuntime) async -> (String, Int?) {
        guard let url = args["url"] as? String, !url.isEmpty else { return ("缺少 url", 1) }
        let maxChars = max(500, min((args["max_chars"] as? Int) ?? 12000, 40000))
        guard let u = URL(string: url) else { return ("URL 无效", 1) }
        var req = URLRequest(url: u)
        req.timeoutInterval = 30
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) OpenCodeMobile/1.0", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let ctype = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
            if ctype.contains("html") {
                text = stripHTML(text)
            }
            if text.count > maxChars { text = String(text.prefix(maxChars)) + "\n…[已截断]" }
            return ("HTTP \(code)\n" + text, code >= 400 ? 1 : 0)
        } catch {
            return ("抓取失败: \(error.localizedDescription)", 1)
        }
    }

    static func stripHTML(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "(?is)<script[^>]*>.*?</script>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?is)<style[^>]*>.*?</style>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div|li|h[1-6]|tr|pre)>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?s)<[^>]+>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n\\s*\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
