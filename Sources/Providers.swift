import AppKit
import Foundation

// MARK: - Model

struct UsageWindow: Codable, Equatable, Identifiable {
    var id: String { label }
    var label: String
    var usedPercent: Double
    var resetsAt: Date?

    /// If the window already rolled over, the old number no longer applies.
    func percent(now: Date = Date()) -> Double {
        if let r = resetsAt, r < now { return 0 }
        return max(0, min(100, usedPercent))
    }
}

struct ProviderState: Codable, Equatable {
    var windows: [UsageWindow] = []
    var ringIndex: Int = 0
    var updatedAt: Date? = nil
    var error: String? = nil
    var note: String? = nil
    var stale: Bool = false
    var plan: String? = nil

    var ring: UsageWindow? {
        windows.indices.contains(ringIndex) ? windows[ringIndex] : windows.first
    }
}

enum ProviderID: String, CaseIterable, Codable {
    case codex, claude, antigravity

    var title: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        }
    }
    var bundleIDs: [String] {
        switch self {
        case .codex: return ["com.openai.codex", "com.openai.chat"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .antigravity: return ["com.google.antigravity", "com.google.Antigravity"]
        }
    }
    var appNames: [String] {
        switch self {
        case .codex: return ["Codex", "ChatGPT"]
        case .claude: return ["Claude"]
        case .antigravity: return ["Antigravity"]
        }
    }
    var symbol: String {
        switch self {
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .claude: return "sparkle"
        case .antigravity: return "arrow.up.forward"
        }
    }
}

/// Uses the icon of the app the user already has installed.
@MainActor
enum AppIcons {
    static var cache: [ProviderID: NSImage] = [:]
    static var missing: Set<ProviderID> = []

    static func icon(for id: ProviderID) -> NSImage? {
        if let c = cache[id] { return c }
        if missing.contains(id) { return nil }
        // A custom icon shipped in the app (Resources/<id>.png) wins.
        if let r = Bundle.main.url(forResource: id.rawValue, withExtension: "png"), let img = NSImage(contentsOf: r) {
            cache[id] = img
            return img
        }
        var url: URL? = nil
        // Exact app name first (so "Antigravity.app" wins over "Antigravity IDE.app").
        outer: for n in id.appNames {
            for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
                let p = "\(dir)/\(n).app"
                if FileManager.default.fileExists(atPath: p) { url = URL(fileURLWithPath: p); break outer }
            }
        }
        if url == nil {
            for b in id.bundleIDs {
                if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) { url = u; break }
            }
        }
        guard let u = url else { missing.insert(id); return nil }
        let img = NSWorkspace.shared.icon(forFile: u.path)
        cache[id] = img
        return img
    }
}

// MARK: - Codex (weekly only — Pro plan)

struct CodexProvider {
    static var home: String {
        ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
    }

    func fetch() async -> ProviderState {
        let api = await fetchAPI()
        if !api.windows.isEmpty { return api }
        if var logs = Self.fromLogs() {
            logs.note = "נקרא מהסשן האחרון של Codex"
            return logs
        }
        return api
    }

    func fetchAPI() async -> ProviderState {
        var st = ProviderState()
        guard let data = FileManager.default.contents(atPath: Self.home + "/auth.json"),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tokens = obj["tokens"] as? [String: Any],
              let access = tokens["access_token"] as? String else {
            st.error = "לא נמצאה התחברות ל-Codex (הרץ codex login)"
            return st
        }
        var req = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        req.timeoutInterval = 15
        req.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        if let acc = tokens["account_id"] as? String { req.setValue(acc, forHTTPHeaderField: "ChatGPT-Account-Id") }
        req.setValue("codex_cli_rs/0.60.0 (Mac OS; arm64)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (o, code, raw) = try await HTTP.send(req)
            Debug.log("CODEX \(code): \(raw)")
            guard code == 200, let d = o as? [String: Any] else {
                st.error = (code == 401 || code == 403) ? "ההתחברות ל-Codex פגה — פתח את Codex כדי לרענן" : "Codex החזיר שגיאה \(code)"
                return st
            }
            st.plan = d["plan_type"] as? String
            var wins: [(UsageWindow, Double)] = []
            if let rl = d["rate_limit"] as? [String: Any] {
                for key in ["primary_window", "secondary_window"] {
                    guard let w = rl[key] as? [String: Any], let used = jnum(w["used_percent"]) else { continue }
                    let secs = jnum(w["limit_window_seconds"]) ?? 0
                    var reset = jdate(w["reset_at"])
                    if reset == nil, let after = jnum(w["reset_after_seconds"]) { reset = Date().addingTimeInterval(after) }
                    wins.append((UsageWindow(label: Self.label(seconds: secs), usedPercent: used, resetsAt: reset), secs))
                }
            }
            st.windows = Self.pickWeekly(wins)
            if st.windows.isEmpty { st.error = "Codex לא החזיר נתוני שימוש" } else { st.updatedAt = Date() }
        } catch {
            st.error = "אין חיבור לשרת של Codex"
        }
        return st
    }

    static func label(seconds s: Double) -> String {
        if s >= 6 * 86400 { return "השבוע" }
        if s >= 3600 { return "\(Int((s / 3600).rounded())) שעות" }
        if s > 0 { return "\(Int(s / 60)) דקות" }
        return "שימוש"
    }

    static func pickWeekly(_ wins: [(UsageWindow, Double)]) -> [UsageWindow] {
        let weekly = wins.filter { $0.1 >= 6 * 86400 }.map { $0.0 }
        if !weekly.isEmpty { return weekly }
        return wins.sorted { $0.1 > $1.1 }.prefix(1).map { $0.0 }
    }

    /// Fallback: the newest Codex session log carries the latest rate-limit snapshot.
    static func fromLogs() -> ProviderState? {
        let fm = FileManager.default
        var files: [(URL, Date)] = []
        for dir in [home + "/sessions", home + "/archived_sessions"] {
            guard let en = fm.enumerator(at: URL(fileURLWithPath: dir),
                                         includingPropertiesForKeys: [.contentModificationDateKey],
                                         options: [.skipsHiddenFiles]) else { continue }
            for case let u as URL in en where u.pathExtension == "jsonl" {
                let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                files.append((u, d))
            }
        }
        files.sort { $0.1 > $1.1 }
        for (u, mtime) in files.prefix(6) {
            guard let h = try? FileHandle(forReadingFrom: u) else { continue }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            let start: UInt64 = size > 600_000 ? size - 600_000 : 0
            try? h.seek(toOffset: start)
            let text = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
            for line in text.split(separator: "\n").reversed() where line.contains("rate_limits") {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)),
                      let rl = findKey(o, "rate_limits") as? [String: Any] else { continue }
                let ts = jdate((o as? [String: Any])?["timestamp"]) ?? mtime
                var wins: [(UsageWindow, Double)] = []
                for key in ["primary", "secondary"] {
                    guard let w = rl[key] as? [String: Any], var used = jnum(w["used_percent"]) else { continue }
                    let secs = (jnum(w["window_minutes"]) ?? 0) * 60
                    var reset = jdate(w["resets_at"])
                    if reset == nil, let r = jnum(w["resets_in_seconds"]) { reset = ts.addingTimeInterval(r) }
                    if var r = reset, r < Date() {
                        used = 0
                        if secs > 0 { while r < Date() { r = r.addingTimeInterval(secs) } ; reset = r } else { reset = nil }
                    }
                    wins.append((UsageWindow(label: label(seconds: secs), usedPercent: used, resetsAt: reset), secs))
                }
                if wins.isEmpty { continue }
                var st = ProviderState()
                st.windows = pickWeekly(wins)
                st.updatedAt = ts
                return st
            }
        }
        return nil
    }
}

// MARK: - Claude (reads Claude Code's own login, read-only)

actor ClaudeProvider {
    static let shared = ClaudeProvider()
    private var token: String?
    private var expires: Date?

    func fetch() async -> ProviderState {
        if token == nil || (expires.map { $0 < Date() } ?? false) { loadToken() }
        guard let tok = token else {
            return ProviderState(error: "לא נמצאה התחברות ל-Claude Code (הרץ claude והתחבר)")
        }
        if let e = expires, e < Date() {
            return ProviderState(error: "ההתחברות של Claude Code פגה — פתח את Claude Code כדי לרענן")
        }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        req.timeoutInterval = 15
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("claude-code/2.1.0", forHTTPHeaderField: "User-Agent")
        do {
            let (o, code, raw) = try await HTTP.send(req)
            Debug.log("CLAUDE \(code): \(raw)")
            if code == 401 || code == 403 {
                token = nil
                return ProviderState(error: "ההתחברות של Claude Code פגה — פתח את Claude Code כדי לרענן")
            }
            guard code == 200, let d = o as? [String: Any] else {
                return ProviderState(error: "Claude החזיר שגיאה \(code)")
            }
            var st = ProviderState()
            // Preferred: the "limits" list — the same rows Claude's own usage panel shows
            // (5-hour, weekly all models, weekly per model such as Fable…).
            if let limits = d["limits"] as? [[String: Any]], !limits.isEmpty {
                var weeklyAll: Int? = nil
                let ordered = limits.sorted { Self.order($0) < Self.order($1) }
                for l in ordered {
                    guard let pct = jnum(l["percent"]) ?? jnum(l["percent_precise"]) else { continue }
                    let label = Self.label(for: l)
                    if (l["kind"] as? String) == "weekly_all" { weeklyAll = st.windows.count }
                    st.windows.append(UsageWindow(label: label, usedPercent: pct, resetsAt: jdate(l["resets_at"])))
                }
                if let w = weeklyAll { st.ringIndex = w }
                else if let w = st.windows.firstIndex(where: { $0.label.hasPrefix("השבוע") }) { st.ringIndex = w }
                // Per-model weekly limits that appear only as seven_day_<model> fields.
                for k in d.keys.sorted() where k.hasPrefix("seven_day_") {
                    guard let w = d[k] as? [String: Any], let u = jnum(w["utilization"]) else { continue }
                    let name = k.dropFirst("seven_day_".count).replacingOccurrences(of: "_", with: " ").capitalized
                    if st.windows.contains(where: { $0.label.lowercased().contains(name.lowercased()) }) { continue }
                    st.windows.append(UsageWindow(label: "השבוע · \(name)", usedPercent: u, resetsAt: jdate(w["resets_at"])))
                }
            }
            // Fallback: the older seven_day / five_hour fields.
            if st.windows.isEmpty {
                func add(_ key: String, _ label: String) {
                    if let w = d[key] as? [String: Any], let u = jnum(w["utilization"]) {
                        st.windows.append(UsageWindow(label: label, usedPercent: u, resetsAt: jdate(w["resets_at"])))
                    }
                }
                add("five_hour", "5 שעות")
                add("seven_day", "השבוע · כל המודלים")
                for k in d.keys.sorted() where k.hasPrefix("seven_day_") {
                    let name = k.dropFirst("seven_day_".count).replacingOccurrences(of: "_", with: " ").capitalized
                    add(k, "השבוע · \(name)")
                }
                st.ringIndex = st.windows.firstIndex(where: { $0.label.hasPrefix("השבוע") }) ?? 0
            }
            if st.windows.isEmpty {
                st.error = "Claude לא החזיר נתוני שימוש"
            } else {
                st.updatedAt = Date()
            }
            return st
        } catch {
            return ProviderState(error: "אין חיבור לשרת של Claude")
        }
    }

    static func order(_ l: [String: Any]) -> Int {
        let kind = (l["kind"] as? String ?? "").lowercased()
        let group = (l["group"] as? String ?? "").lowercased()
        if kind == "session" || group == "session" { return 0 }
        if kind == "weekly_all" { return 1 }
        if group == "weekly" || kind.hasPrefix("weekly") { return 2 }
        return 3
    }

    static func scopeName(_ scope: Any?) -> String? {
        if let s = scope as? String, !s.isEmpty { return s }
        if let d = scope as? [String: Any] {
            for k in ["display_name", "name", "label"] {
                if let s = d[k] as? String, !s.isEmpty { return s }
            }
            // e.g. {"model": {"display_name": "Fable"}, "surface": null}
            for k in ["model", "surface", "product"] {
                if let n = scopeName(d[k]) { return n }
            }
        }
        return nil
    }

    static func label(for l: [String: Any]) -> String {
        let kind = (l["kind"] as? String ?? "").lowercased()
        let group = (l["group"] as? String ?? "").lowercased()
        if kind == "session" || group == "session" { return "5 שעות" }
        if kind == "weekly_all" { return "השבוע · כל המודלים" }
        var name = scopeName(l["scope"]) ?? (l["display_name"] as? String)
        if name == nil {
            var k = kind
            for p in ["weekly_", "seven_day_"] where k.hasPrefix(p) { k = String(k.dropFirst(p.count)) }
            name = k.replacingOccurrences(of: "_", with: " ").capitalized
        }
        let prettified = name!.prefix(1).uppercased() + name!.dropFirst()
        if group == "weekly" || kind.hasPrefix("weekly") { return "השבוע · \(prettified)" }
        return prettified
    }

    private func loadToken() {
        var raw: String? = nil
        let (code, out) = Shell.run("/usr/bin/security", ["find-generic-password", "-s", "Claude Code-credentials", "-w"])
        if code == 0, !out.isEmpty { raw = out }
        if raw == nil, let s = try? String(contentsOfFile: NSHomeDirectory() + "/.claude/.credentials.json", encoding: .utf8) {
            raw = s
        }
        guard let r = raw,
              let data = r.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oa = obj["claudeAiOauth"] as? [String: Any],
              let at = oa["accessToken"] as? String else {
            token = nil
            return
        }
        token = at
        if let e = jnum(oa["expiresAt"]) {
            expires = Date(timeIntervalSince1970: e > 1e12 ? e / 1000 : e)
        } else {
            expires = nil
        }
    }
}

// MARK: - Antigravity (local language server, no login needed)

actor AntigravityProvider {
    static let shared = AntigravityProvider()

    struct Server {
        var pid: Int
        var csrf: String
        var extPort: Int?
        var extCsrf: String?
        var isApp: Bool
    }
    struct Endpoint {
        var port: Int
        var https: Bool
        var token: String
    }
    struct Row {
        var label: String
        var group: String?
        var remaining: Double?
        var reset: Date?
        var window: String? = nil
    }

    private var cached: Endpoint?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 4
        return URLSession(configuration: c, delegate: LoopbackTrust(), delegateQueue: nil)
    }()

    func fetch() async -> ProviderState {
        if let ep = cached, let st = await query(ep) { return st }
        cached = nil
        let servers = Self.findServers()
        if servers.isEmpty {
            return ProviderState(error: "המכסות מגיעות מאפליקציית Antigravity (לא מה-IDE) — פתח אותה כדי לעדכן")
        }
        for s in servers {
            var eps = Self.listeningPorts(pid: s.pid).map { Endpoint(port: $0, https: true, token: s.csrf) }
            if let p = s.extPort { eps.append(Endpoint(port: p, https: false, token: s.extCsrf ?? s.csrf)) }
            for ep in eps {
                if let st = await query(ep) { cached = ep; return st }
            }
        }
        return ProviderState(error: "לא הצלחתי לקרוא מכסות מ-Antigravity")
    }

    private func query(_ ep: Endpoint) async -> ProviderState? {
        for method in ["RetrieveUserQuotaSummary", "GetUserStatus"] {
            guard let obj = await call(ep, method) else { continue }
            if let st = Self.parse(obj, summary: method == "RetrieveUserQuotaSummary") { return st }
        }
        return nil
    }

    private func call(_ ep: Endpoint, _ method: String) async -> Any? {
        let scheme = ep.https ? "https" : "http"
        guard let url = URL(string: "\(scheme)://127.0.0.1:\(ep.port)/exa.language_server_pb.LanguageServerService/\(method)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue(ep.token, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        let body: [String: Any] = ["metadata": ["ideName": "antigravity", "extensionName": "antigravity",
                                                "locale": "en", "ideVersion": "unknown"]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let r = try? await HTTP.send(req, session: session) else { return nil }
        let (o, code, raw) = r
        Debug.log("AG \(method) port=\(ep.port) https=\(ep.https) -> \(code): \(raw)")
        return code == 200 ? o : nil
    }

    static func findServers() -> [Server] {
        let out = Shell.run("/bin/ps", ["-axww", "-o", "pid=,command="]).1
        var res: [Server] = []
        for line in out.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            let low = l.lowercased()
            guard low.contains("antigravity"),
                  low.contains("language_server") || low.contains("language-server"),
                  low.contains("csrf_token") else { continue }
            let parts = l.split(separator: " ").map(String.init)
            guard let pid = Int(parts.first ?? "") else { continue }
            func flag(_ name: String) -> String? {
                for (i, p) in parts.enumerated() {
                    if p == name, i + 1 < parts.count { return parts[i + 1] }
                    if p.hasPrefix(name + "=") { return String(p.dropFirst(name.count + 1)) }
                }
                return nil
            }
            guard let csrf = flag("--csrf_token") else { continue }
            res.append(Server(pid: pid,
                              csrf: csrf,
                              extPort: flag("--extension_server_port").flatMap { Int($0) },
                              extCsrf: flag("--extension_server_csrf_token"),
                              isApp: low.contains("antigravity.app") || low.contains("--app_data_dir antigravity")))
        }
        return res.sorted { $0.isApp && !$1.isApp }
    }

    static func listeningPorts(pid: Int) -> [Int] {
        let out = Shell.run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-p", "\(pid)"]).1
        var ports: [Int] = []
        guard let re = try? NSRegularExpression(pattern: #":(\d+) \(LISTEN\)"#) else { return [] }
        for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)) {
            if let r = Range(m.range(at: 1), in: out), let p = Int(out[r]), !ports.contains(p) { ports.append(p) }
        }
        return ports
    }

    static func collect(_ o: Any, label: String?, group: String?, into rows: inout [Row]) {
        if let d = o as? [String: Any] {
            let myLabel = (d["displayName"] as? String) ?? (d["label"] as? String) ?? label
            var frac = jnum(d["remainingFraction"])
            var reset = jdate(d["resetTime"])
            var hasQuota = d["remainingFraction"] != nil
            if let r = d["remaining"] as? [String: Any] {
                hasQuota = true
                frac = frac ?? jnum(r["remainingFraction"])
                reset = reset ?? jdate(r["resetTime"])
            }
            if let q = d["quotaInfo"] as? [String: Any] {
                hasQuota = true
                frac = frac ?? jnum(q["remainingFraction"])
                reset = reset ?? jdate(q["resetTime"])
            }
            if hasQuota {
                rows.append(Row(label: myLabel ?? "?", group: group, remaining: frac, reset: reset, window: d["window"] as? String))
                return
            }
            let g = d["buckets"] != nil ? myLabel : group
            for (k, v) in d where k != "metadata" {
                collect(v, label: myLabel, group: g, into: &rows)
            }
        } else if let a = o as? [Any] {
            for v in a { collect(v, label: label, group: group, into: &rows) }
        }
    }

    static func isWeekly(_ r: Row) -> Bool {
        let w = (r.window ?? r.label).lowercased()
        return w.contains("week")
    }

    static func windowName(_ r: Row) -> String {
        let w = (r.window ?? r.label).lowercased()
        if w.contains("5h") || w.contains("five") { return "5 שעות" }
        return r.window ?? r.label
    }

    static func groupName(_ g: String?) -> String {
        guard let g else { return "מכסה" }
        let low = g.lowercased()
        if low.contains("gemini") { return "Gemini" }
        if low.contains("claude") || low.contains("gpt") { return "Claude + GPT" }
        return g
    }

    static func parse(_ o: Any, summary: Bool) -> ProviderState? {
        var rows: [Row] = []
        collect(o, label: nil, group: nil, into: &rows)
        rows = rows.filter { $0.remaining != nil && $0.label != "?" }
        guard !rows.isEmpty else { return nil }

        var wins: [UsageWindow] = []
        if summary && rows.contains(where: { $0.group != nil }) {
            // Weekly buckets first, then 5-hour ones.
            let sorted = rows.sorted { Self.isWeekly($0) && !Self.isWeekly($1) }
            for r in sorted {
                let name = "\(Self.groupName(r.group)) · \(Self.isWeekly(r) ? "השבוע" : Self.windowName(r))"
                wins.append(UsageWindow(label: name, usedPercent: (1 - (r.remaining ?? 1)) * 100, resetsAt: r.reset))
            }
            var st = ProviderState()
            st.windows = wins
            st.updatedAt = Date()
            let weekly = wins.indices.filter { wins[$0].label.hasSuffix("השבוע") }
            let pool = weekly.isEmpty ? Array(wins.indices) : weekly
            st.ringIndex = pool.max(by: { wins[$0].usedPercent < wins[$1].usedPercent }) ?? 0
            return st
        } else {
            var pools: [String: Row] = [:]
            for r in rows {
                let low = r.label.lowercased()
                if ["lite", "image", "autocomplete", "embedding"].contains(where: { low.contains($0) }) { continue }
                let pool: String
                if low.contains("gemini") { pool = "Gemini" }
                else if low.contains("claude") || low.contains("gpt") { pool = "Claude + GPT" }
                else { pool = r.label }
                if let cur = pools[pool], (cur.remaining ?? 1) <= (r.remaining ?? 1) { continue }
                pools[pool] = r
            }
            for (k, r) in pools.sorted(by: { $0.key < $1.key }) {
                wins.append(UsageWindow(label: k, usedPercent: (1 - (r.remaining ?? 1)) * 100, resetsAt: r.reset))
            }
        }
        guard !wins.isEmpty else { return nil }
        var st = ProviderState()
        st.windows = wins
        st.updatedAt = Date()
        st.ringIndex = wins.indices.max(by: { wins[$0].usedPercent < wins[$1].usedPercent }) ?? 0
        return st
    }
}

// MARK: - Store

@MainActor
final class UsageStore: ObservableObject {
    @Published var states: [ProviderID: ProviderState] = [:]
    private var timer: Timer?
    private var refreshing = false
    private var lastRefresh = Date.distantPast

    init() {
        if let d = UserDefaults.standard.data(forKey: "usageCache"),
           let s = try? JSONDecoder().decode([ProviderID: ProviderState].self, from: d) {
            states = s.mapValues { var x = $0; x.stale = true; return x }
        }
    }

    func start() {
        refresh()
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refreshIfStale(_ secs: TimeInterval = 45) {
        if Date().timeIntervalSince(lastRefresh) > secs { refresh() }
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        lastRefresh = Date()
        Task { @MainActor in
            async let a = CodexProvider().fetch()
            async let b = ClaudeProvider.shared.fetch()
            async let c = AntigravityProvider.shared.fetch()
            let (ra, rb, rc) = await (a, b, c)
            self.merge(.codex, ra)
            self.merge(.claude, rb)
            self.merge(.antigravity, rc)
            self.refreshing = false
            self.save()
        }
    }

    private func merge(_ id: ProviderID, _ new: ProviderState) {
        var s = new
        if s.windows.isEmpty, let old = states[id], !old.windows.isEmpty {
            s.windows = old.windows
            s.ringIndex = old.ringIndex
            s.updatedAt = old.updatedAt
            s.stale = true
        }
        states[id] = s
    }

    private func save() {
        if let d = try? JSONEncoder().encode(states) {
            UserDefaults.standard.set(d, forKey: "usageCache")
        }
    }
}
