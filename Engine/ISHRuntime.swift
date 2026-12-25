//
//  ISHRuntime.swift
//  OpenCode Mobile — Swift wrapper around the embedded iSH kernel
//

import Foundation
import UIKit

struct ShellResult {
    var exitCode: Int
    var stdout: String
    var stderr: String
    var timedOut: Bool
    var duration: Double

    var combined: String {
        if stderr.isEmpty { return stdout }
        if stdout.isEmpty { return stderr }
        return stdout + "\n" + stderr
    }
}

enum RuntimeState: Equatable {
    case idle
    case preparing(String)
    case ready
    case failed(String)
}

@MainActor
final class ISHRuntime: ObservableObject {
    static let shared = ISHRuntime()

    @Published var state: RuntimeState = .idle
    @Published var consoleText: String = ""
    @Published var consoleRunning: Bool = false

    private let kernel: OCMShellKernel = OCMShellKernel.shared()
    private var consoleHandlerInstalled = false

    var rootfsURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ocm-rootfs", isDirectory: true)
    }

    var rootfsPath: String { rootfsURL.path }

    // MARK: - Bootstrap

    func prepare() async {
        if state == .ready { return }
        state = .preparing("准备 Alpine rootfs…")
        let root = await Task.detached(priority: .userInitiated) { [rootfsURL] in
            Self.ensureRootfsInstalled(at: rootfsURL)
        }.value
        guard let root else {
            state = .failed("rootfs 安装失败")
            return
        }

        state = .preparing("启动 iSH 内核…")
        let rc = await Task.detached(priority: .userInitiated) { () -> Int32 in
            // write resolv.conf based on the host's current DNS
            Self.writeResolvConf(rootfsData: root.appendingPathComponent("data"))
            return OCMShellKernel.shared().boot(withRootfsPath: root.path)
        }.value
        if rc != 0 {
            state = .failed("内核启动失败 (\(rc))")
            return
        }
        state = .ready
    }

    nonisolated static func ensureRootfsInstalled(at dest: URL) -> URL? {
        let fm = FileManager.default
        let marker = dest.appendingPathComponent(".ocm-rootfs-version")
        let dataDir = dest.appendingPathComponent("data")
        if fm.fileExists(atPath: marker.path), fm.fileExists(atPath: dataDir.path) {
            return dest
        }
        // Find bundled rootfs (folder reference: alpine-rootfs)
        guard let bundled = Bundle.main.url(forResource: "alpine-rootfs", withExtension: nil) else {
            return nil
        }
        do {
            if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Copy the whole bundled tree (preserves data/ + meta.db)
            try fm.copyItem(at: bundled, to: dest)
            try "1".write(to: marker, atomically: true, encoding: .utf8)
            return dest
        } catch {
            NSLog("[OCM] rootfs install failed: \(error)")
            return nil
        }
    }

    nonisolated static func writeResolvConf(rootfsData: URL) {
        let conf = rootfsData.appendingPathComponent("etc/resolv.conf")
        var servers: [String] = []
        if let dns = currentDNS() { servers = dns }
        if servers.isEmpty { servers = ["8.8.8.8", "8.8.4.4", "1.1.1.1"] }
        let text = servers.map { "nameserver \($0)" }.joined(separator: "\n") + "\n"
        try? text.write(to: conf, atomically: true, encoding: .utf8)
    }

    nonisolated static func currentDNS() -> [String]? {
        var addrs: [String] = []
        if let d = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) {
            for line in d.split(separator: "\n") where line.hasPrefix("nameserver") {
                let parts = line.split(separator: " ")
                if parts.count >= 2 { addrs.append(String(parts[1])) }
            }
        }
        return addrs.isEmpty ? nil : addrs
    }

    // MARK: - Command execution

    func run(command: String, cwd: String? = nil, timeout: Double = 120, env: [String: String]? = nil) async -> ShellResult {
        if state != .ready { await prepare() }
        guard state == .ready else {
            return ShellResult(exitCode: -1, stdout: "", stderr: "runtime not ready", timedOut: false, duration: 0)
        }
        return await withCheckedContinuation { cont in
            let pid = kernel.runCommand(command, cwd: cwd, env: env, timeout: timeout, lineCallback: nil) { r in
                var out = r.stdoutText
                var err = r.stderrText
                if out.count > 60000 { out = String(out.prefix(60000)) + "\n…[输出截断]" }
                if err.count > 20000 { err = String(err.prefix(20000)) + "\n…[输出截断]" }
                cont.resume(returning: ShellResult(exitCode: Int(r.exitCode), stdout: out, stderr: err, timedOut: r.timedOut, duration: r.duration))
            }
            if pid < 0 {
                cont.resume(returning: ShellResult(exitCode: -1, stdout: "", stderr: "spawn failed", timedOut: false, duration: 0))
            }
        }
    }

    // MARK: - Console (interactive terminal)

    func startConsole(cols: Int, rows: Int) {
        if state != .ready { return }
        guard !consoleRunning else { return }
        consoleText = ""
        if !consoleHandlerInstalled {
            consoleHandlerInstalled = true
            kernel.consoleOutput = { [weak self] data in
                Task { @MainActor in
                    guard let self else { return }
                    if let s = String(data: data, encoding: .utf8) {
                        self.consoleText += s
                        if self.consoleText.count > 200_000 {
                            self.consoleText = String(self.consoleText.suffix(120_000))
                        }
                    }
                }
            }
        }
        let pid = kernel.startConsole(withColumns: Int32(cols), rows: Int32(rows))
        consoleRunning = pid > 0
    }

    func consoleSend(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        kernel.consoleInput(data)
    }

    func consoleResize(cols: Int, rows: Int) {
        kernel.setConsoleSize(Int32(cols), rows: Int32(rows))
    }

    func consoleKill() {
        _ = kernel.killConsole()
        consoleRunning = false
    }

    // MARK: - Files

    /// Host URL backing a guest path (for fast native file browsing).
    func hostURL(forGuestPath path: String) -> URL {
        let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return rootfsURL.appendingPathComponent("data").appendingPathComponent(clean)
    }
}
