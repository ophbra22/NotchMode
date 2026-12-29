import AppKit
import SwiftUI
import ServiceManagement

// MARK: - Entry point

@main
@MainActor
enum NotchModeMain {
    static let delegate = AppDelegate()

    static func main() {
        if CommandLine.arguments.contains("--probe") {
            Probe.run()
            return
        }
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var store: UsageStore!
    var awake: KeepAwake!
    var shelf: ShelfStore!
    var ui: NotchUIState!
    var controller: NotchController!
    private var sigSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = UsageStore()
        awake = KeepAwake()
        shelf = ShelfStore()
        ui = NotchUIState()
        controller = NotchController(store: store, awake: awake, shelf: shelf, ui: ui)
        controller.show()
        store.start()

        // Quit cleanly on SIGTERM so "keep awake" is always switched back off.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        src.resume()
        sigSource = src

        if !UserDefaults.standard.bool(forKey: "didSetupLogin") {
            UserDefaults.standard.set(true, forKey: "didSetupLogin")
            try? SMAppService.mainApp.register()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        awake?.shutdown()
    }
}

// MARK: - Small helpers

enum Debug {
    static var enabled = false
    static func log(_ s: String) {
        if enabled { print(s) }
    }
}

enum Shell {
    /// Runs a binary and returns (exit code, stdout).
    static func run(_ path: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

enum HTTP {
    static func send(_ req: URLRequest, session: URLSession = .shared) async throws -> (Any?, Int, String) {
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let raw = String(decoding: data.prefix(6000), as: UTF8.self)
        return (try? JSONSerialization.jsonObject(with: data), code, raw)
    }
}

/// Accepts the self-signed certificate of local servers (Antigravity language server) only.
final class LoopbackTrust: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           space.host == "127.0.0.1" || space.host == "localhost",
           let trust = space.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

func jnum(_ a: Any?) -> Double? {
    if a is NSNull { return nil }
    if let n = a as? NSNumber { return n.doubleValue }
    if let s = a as? String { return Double(s) }
    return nil
}

func jdate(_ a: Any?) -> Date? {
    if let n = a as? NSNumber {
        let v = n.doubleValue
        return v <= 0 ? nil : Date(timeIntervalSince1970: v > 1e12 ? v / 1000 : v)
    }
    guard var s = a as? String, !s.isEmpty else { return nil }
    if let v = Double(s) {
        return v <= 0 ? nil : Date(timeIntervalSince1970: v > 1e12 ? v / 1000 : v)
    }
    if let r = s.range(of: #"\.\d+"#, options: .regularExpression) { s.removeSubrange(r) }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

func findKey(_ o: Any, _ key: String) -> Any? {
    if let d = o as? [String: Any] {
        if let v = d[key], !(v is NSNull) { return v }
        for v in d.values { if let f = findKey(v, key) { return f } }
    } else if let a = o as? [Any] {
        for v in a { if let f = findKey(v, key) { return f } }
    }
    return nil
}

// MARK: - Diagnostics:  NotchMode --probe

enum Probe {
    @MainActor
    static func printScreens() {
        _ = NSApplication.shared
        for s in NSScreen.screens {
            print("== Screen frame=\(s.frame) visible=\(s.visibleFrame) safeTop=\(s.safeAreaInsets.top) auxL=\(String(describing: s.auxiliaryTopLeftArea)) auxR=\(String(describing: s.auxiliaryTopRightArea))")
        }
    }

    @MainActor
    static func run() {
        printScreens()
        Debug.enabled = true
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            let a = await CodexProvider().fetch()
            print("== Codex:", describe(a))
            let b = await ClaudeProvider.shared.fetch()
            print("== Claude:", describe(b))
            let ps = Shell.run("/bin/ps", ["-axww", "-o", "pid=,command="]).1
            for line in ps.split(separator: "\n") {
                let low = line.lowercased()
                guard low.contains("antigravity") || low.contains("language_server") || low.contains("/agy") else { continue }
                let red = String(line).replacingOccurrences(of: #"(csrf_token[= ])\S+"#, with: "$1<x>", options: .regularExpression)
                print("== PS:", String(red.prefix(500)))
            }
            let home = NSHomeDirectory()
            for cmd in ["ls -la \(home)/.antigravity \(home)/.antigravity-ide 2>&1 | head -40",
                        "find '/Applications/Antigravity IDE.app' /Applications/Antigravity.app \(home)/.antigravity \(home)/.antigravity-ide -maxdepth 7 -iname '*language*server*' 2>/dev/null | head",
                        "ls '/Applications/Antigravity IDE.app/Contents/Resources/app/extensions' 2>/dev/null | grep -i -E 'anti|agent|google|gemini'",
                        "command -v agy; ls \(home)/.local/bin 2>/dev/null | head",
                        "/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN 2>/dev/null | grep -i -E 'antigr|electron|language|agy' | head -20"] {
                print("== $ \(cmd)")
                print(Shell.run("/bin/bash", ["-c", cmd]).1)
            }
            let servers = AntigravityProvider.findServers()
            for s in servers {
                print("== AG server pid=\(s.pid) app=\(s.isApp) ext=\(s.extPort.map(String.init) ?? "-") ports=\(AntigravityProvider.listeningPorts(pid: s.pid))")
            }
            let c = await AntigravityProvider.shared.fetch()
            print("== Antigravity:", describe(c))
            sem.signal()
        }
        sem.wait()
    }

    static func describe(_ s: ProviderState) -> String {
        var parts = s.windows.map { w in
            "[\(w.label)] \(Int(w.usedPercent.rounded()))% reset=\(w.resetsAt.map { "\($0)" } ?? "-")"
        }
        if let e = s.error { parts.append("ERROR: \(e)") }
        if let n = s.note { parts.append("note: \(n)") }
        return parts.joined(separator: " | ")
    }
}
