//
//  FileBrowserView.swift
//  OpenCode Mobile — browse the Alpine rootfs through the host filesystem
//

import SwiftUI

struct FileEntry: Identifiable, Hashable {
    let name: String
    let isDir: Bool
    let size: Int64
    var id: String { name }
}

struct FileBrowserView: View {
    let path: String
    @EnvironmentObject var runtime: ISHRuntime
    @State private var entries: [FileEntry] = []
    @State private var preview: FilePreview?
    @State private var loadError: String?

    var body: some View {
        List {
            if let loadError {
                Text(loadError).font(.footnote).foregroundStyle(.orange)
            }
            if entries.isEmpty && loadError == nil {
                Text("空目录").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(entries) { e in
                if e.isDir {
                    NavigationLink {
                        FileBrowserView(path: join(path, e.name))
                    } label: {
                        row(e)
                    }
                } else {
                    Button {
                        openFile(e)
                    } label: {
                        row(e)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle(path == "/" ? "/" : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await runtime.prepare()
            reload()
        }
        .refreshable { reload() }
        .sheet(item: $preview) { p in
            NavigationStack {
                ScrollView {
                    Text(p.content)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .textSelection(.enabled)
                }
                .navigationTitle(p.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { preview = nil }
                    }
                }
            }
        }
    }

    private func row(_ e: FileEntry) -> some View {
        HStack(spacing: 10) {
            Image(systemName: e.isDir ? "folder.fill" : "doc.text")
                .foregroundStyle(e.isDir ? Color.accentColor : Color.secondary)
                .frame(width: 20)
            Text(e.name).lineLimit(1)
            Spacer()
            if !e.isDir {
                Text(byteString(e.size)).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private func join(_ a: String, _ b: String) -> String {
        a.hasSuffix("/") ? a + b : a + "/" + b
    }

    private func reload() {
        let host = runtime.hostURL(forGuestPath: path)
        do {
            let items = try FileManager.default.contentsOfDirectory(atPath: host.path)
            var out: [FileEntry] = []
            for name in items {
                let full = host.appendingPathComponent(name)
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: full.path, isDirectory: &isDir)
                var size: Int64 = 0
                if let attrs = try? FileManager.default.attributesOfItem(atPath: full.path),
                   let n = attrs[.size] as? NSNumber {
                    size = n.int64Value
                }
                out.append(FileEntry(name: name, isDir: isDir.boolValue, size: size))
            }
            out.sort { ($0.isDir ? 0 : 1, $0.name.lowercased()) < ($1.isDir ? 0 : 1, $1.name.lowercased()) }
            entries = out
            loadError = nil
        } catch {
            entries = []
            loadError = "无法读取目录：\(error.localizedDescription)"
        }
    }

    private func openFile(_ e: FileEntry) {
        let host = runtime.hostURL(forGuestPath: join(path, e.name))
        guard let data = try? Data(contentsOf: host) else {
            preview = FilePreview(title: e.name, content: "[无法读取]")
            return
        }
        let shown = data.prefix(200_000)
        if let text = String(data: Data(shown), encoding: .utf8) {
            preview = FilePreview(title: e.name, content: text)
        } else {
            preview = FilePreview(title: e.name, content: "[二进制文件 · \(byteString(Int64(data.count)))]")
        }
    }

    private func byteString(_ n: Int64) -> String {
        if n < 1024 { return "\(n) B" }
        if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
        return String(format: "%.1f MB", Double(n) / 1024 / 1024)
    }
}

struct FilePreview: Identifiable {
    let id = UUID()
    let title: String
    let content: String
}