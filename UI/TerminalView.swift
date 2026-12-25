//
//  TerminalView.swift
//  OpenCode Mobile — interactive shell on the iSH PTY console
//

import SwiftUI

struct TerminalView: View {
    @EnvironmentObject var runtime: ISHRuntime
    @State private var line: String = ""
    @FocusState private var focused: Bool

    private let bg = Color(red: 0.04, green: 0.05, blue: 0.06)

    var body: some View {
        VStack(spacing: 0) {
            switch runtime.state {
            case .ready:
                console
            case .failed(let msg):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text(msg).font(.callout)
                    Button("重试") { Task { await runtime.prepare() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            default:
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在启动 iSH 内核…").font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(bg.ignoresSafeArea())
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    runtime.consoleKill()
                    runtime.startConsole(cols: 100, rows: 30)
                } label: { Image(systemName: "arrow.clockwise") }
                .disabled(runtime.state != .ready)
            }
        }
        .onAppear {
            Task {
                await runtime.prepare()
                if runtime.state == .ready && !runtime.consoleRunning {
                    runtime.startConsole(cols: 100, rows: 30)
                }
            }
        }
    }

    private var console: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(Self.stripANSI(runtime.consoleText))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color(red: 0.85, green: 0.9, blue: 0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                    Color.clear.frame(height: 1).id("term-bottom")
                }
                .onChange(of: runtime.consoleText) { _ in
                    proxy.scrollTo("term-bottom", anchor: .bottom)
                }
            }
            .background(bg)

            HStack(spacing: 6) {
                Text("$").font(.system(size: 13, design: .monospaced)).foregroundStyle(.green)
                TextField("输入命令，回车执行", text: $line)
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit { sendLine() }
                Button {
                    runtime.consoleSend("\u{3}")
                } label: { Image(systemName: "ctrl.circle").font(.body) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.06))
        }
    }

    private func sendLine() {
        let text = line
        line = ""
        runtime.consoleSend(text + "\n")
    }

    static func stripANSI(_ s: String) -> String {
        var out = ""
        var it = s.unicodeScalars.makeIterator()
        var pending: [Unicode.Scalar] = []
        while let c = it.next() {
            if c.value == 0x1B {
                // skip CSI sequence
                var next = it.next()
                if let n = next, n == "[" {
                    while let ch = it.next() {
                        if (ch.value >= 0x40 && ch.value <= 0x7E) { break }
                    }
                } else if let n = next {
                    if n == "]" { // OSC: skip until BEL or ST
                        while let ch = it.next() {
                            if ch.value == 0x07 { break }
                        }
                    }
                }
                pending.removeAll()
                continue
            }
            if c.value == 0x0D {
                // carriage return: drop a trailing partial line
                if let lastNL = out.lastIndex(of: "\n") {
                    out = String(out[out.startIndex...lastNL])
                } else {
                    out = ""
                }
                continue
            }
            if c.value == 0x08 {
                if !out.isEmpty { out.removeLast() }
                continue
            }
            out.unicodeScalars.append(c)
        }
        return out
    }
}
