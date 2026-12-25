//
//  MessageComponents.swift
//  OpenCode Mobile — markdown renderer and tool call cards
//

import SwiftUI

// MARK: - Markdown

enum MarkdownSegment {
    case text(String)
    case code(lang: String, code: String)
}

struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.segments(text).enumerated()), id: \.offset) { _, seg in
                switch seg {
                case .text(let t):
                    if let attr = try? AttributedString(markdown: t,
                                                         options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(attr).font(.body)
                    } else {
                        Text(t).font(.body)
                    }
                case .code(let lang, let code):
                    VStack(alignment: .leading, spacing: 0) {
                        if !lang.isEmpty {
                            Text(lang)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.top, 6)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(code)
                                .font(.system(.footnote, design: .monospaced))
                                .padding(10)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    static func segments(_ text: String) -> [MarkdownSegment] {
        var out: [MarkdownSegment] = []
        var rest = text
        while let start = rest.range(of: "```") {
            let before = String(rest[rest.startIndex..<start.lowerBound])
            if !before.isEmpty { out.append(.text(before)) }
            let afterFence = rest[start.upperBound...]
            guard let end = afterFence.range(of: "```") else {
                out.append(.code(lang: "", code: String(afterFence)))
                return out
            }
            let block = String(afterFence[afterFence.startIndex..<end.lowerBound])
            var lang = ""
            var code = block
            if let nl = block.firstIndex(of: "\n") {
                lang = String(block[block.startIndex..<nl]).trimmingCharacters(in: .whitespaces)
                code = String(block[block.index(after: nl)...])
            }
            out.append(.code(lang: lang, code: code))
            rest = String(afterFence[end.upperBound...])
        }
        if !rest.isEmpty { out.append(.text(rest)) }
        return out
    }
}

// MARK: - Tool call card

struct ToolCallCard: View {
    let record: ToolCallRecord
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.12)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: iconName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(statusColor)
                        .frame(width: 18)
                    Text(record.name)
                        .font(.system(.footnote, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(shortSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    statusBadge
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().opacity(0.3)
                VStack(alignment: .leading, spacing: 8) {
                    Text("参数")
                        .font(.caption2).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(record.arguments.isEmpty ? "{}" : record.arguments)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !record.output.isEmpty {
                        Text("输出" + (record.exitCode.map { $0 == 0 ? "（退出码 0）" : "（退出码 \($0)）" } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(record.output)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(record.exitCode == 0 || record.exitCode == nil ? Color.primary : Color.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 260)
                    }
                }
                .padding(10)
                .background(Color.black.opacity(0.35))
            }
        }
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(statusColor.opacity(0.25), lineWidth: 0.8))
    }

    private var shortSummary: String {
        let s = record.summary.replacingOccurrences(of: "\n", with: " ")
        return s.count > 70 ? String(s.prefix(70)) + "…" : s
    }

    private var iconName: String {
        switch record.name {
        case "bash": return "terminal"
        case "read_file": return "doc.text"
        case "write_file": return "square.and.pencil"
        case "edit_file": return "pencil"
        case "list_dir": return "folder"
        case "grep": return "magnifyingglass"
        case "glob": return "asterisk.circle"
        case "webfetch": return "globe"
        default: return "wrench.and.screwdriver"
        }
    }

    private var statusColor: Color {
        switch record.status {
        case .pending: return .gray
        case .running: return .blue
        case .completed: return .green
        case .failed: return .orange
        case .denied: return .red
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch record.status {
        case .running:
            ProgressView().scaleEffect(0.55).frame(width: 14, height: 14)
        case .pending:
            Image(systemName: "clock").font(.caption2).foregroundStyle(.secondary)
        case .completed:
            Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.octagon.fill").font(.caption).foregroundStyle(.orange)
        case .denied:
            Image(systemName: "hand.raised.fill").font(.caption).foregroundStyle(.red)
        }
    }
}
